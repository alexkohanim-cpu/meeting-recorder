// Notes while recording: typed text and marked moments, one list, each with its time in the recording.
// They are the meeting's bookmarks (engine/bookmarks.dart), so the finished meeting has them already.
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/bookmarks.dart';
import '../engine/library.dart' show clock;
import '../record/recorder.dart';

/// The notes of the recording under way. It belongs to the recorder, not to a widget: what someone is
/// typing outlives a rebuild, a turned phone and a look at another meeting, and Stop saves it from
/// wherever it is pressed (the screen, the strip, Ctrl+R, the phone's notification).
class LiveNotes extends ChangeNotifier {
  LiveNotes._(this.recorder) {
    recorder.addListener(_follow);
    text.addListener(_typed);
    _follow();
  }

  static final _all = Expando<LiveNotes>();
  static LiveNotes of(Recorder recorder) => _all[recorder] ??= LiveNotes._(recorder);

  final Recorder recorder;
  final text = TextEditingController(); // what is being typed

  /// Newest first. The note still being typed is not in it.
  List<MeetingBookmark> notes = const [];
  ({MeetingBookmark note, Map<String, Object?> saved})? removed; // for Undo, until the next change
  String? error;

  String? get folder => _folder;
  String? _folder;
  double? _from; // when typing started: what was said then is what the note is about
  String? _draft; // the unfinished note is saved too, under this id, so a crash loses two seconds at most
  String _last = '', _saved = '';
  Timer? _saveSoon;

  /// The recorder started or stopped.
  void _follow() {
    if (recorder.folder == _folder) return;
    if (_folder != null && text.text.trim().isNotEmpty) {
      try {
        _save();
        _clear();
      } catch (_) {
        // The words stay in the field for the next recording rather than being thrown away.
      }
    }
    _saveSoon?.cancel();
    _draft = _from = null;
    _folder = recorder.folder;
    _changed();
  }

  void _typed() {
    if (text.text == _last || _folder == null) return; // only the cursor moved
    _last = text.text;
    if (_last.trim().isEmpty) {
      _saveSoon?.cancel();
      _from = null;
      final draft = _draft;
      _draft = null;
      if (draft != null) _try(() => removeMeetingBookmark(_folder!, draft));
      return;
    }
    _from ??= recorder.seconds;
    if (_saveSoon?.isActive ?? false) return; // not put off by typing on
    _saveSoon = Timer(const Duration(seconds: 2), () {
      try {
        _save();
      } catch (_) {
        // Add tries again, and says so if it cannot.
      }
    });
  }

  void _save() {
    final draft = _draft, now = text.text;
    if (draft == null) {
      _draft = addMeetingBookmark(_folder!, _from ?? recorder.seconds, note: now).id;
    } else if (now != _saved) {
      editMeetingBookmark(_folder!, draft, note: now);
    }
    _saved = now;
  }

  void _clear() {
    _draft = _from = null;
    _last = '';
    text.clear();
  }

  void add() {
    if (_folder == null || text.text.trim().isEmpty) return;
    _saveSoon?.cancel();
    if (_try(_save, 'Could not save the note. Free some space on this device, then press Add again.')) {
      _clear();
      _changed();
    }
  }

  /// "Mark this moment": a note without words yet. Null when it could not be saved.
  MeetingBookmark? mark() {
    if (_folder == null) return null;
    MeetingBookmark? made;
    if (_try(() => made = addMeetingBookmark(_folder!, recorder.seconds),
        'Could not save the mark. Free some space on this device, then try again.')) {
      _changed();
    }
    return made;
  }

  /// [folder] is where the note was when its editor opened: the recording may have stopped since.
  bool edit(String folder, MeetingBookmark note, String words) {
    try {
      editMeetingBookmark(folder, note.id, note: words, document: note.document?.toString());
    } catch (_) {
      return false;
    }
    if (folder == _folder) _changed();
    return true;
  }

  void remove(MeetingBookmark note) {
    Map<String, Object?>? saved;
    if (!_try(() => saved = removeMeetingBookmark(_folder!, note.id), 'Could not remove the note. Try again.')) return;
    _changed(gone: (note: note, saved: saved!));
  }

  void undo() {
    final gone = removed;
    if (gone == null || !_try(() => restoreMeetingBookmark(_folder!, gone.saved), 'Could not bring the note back. Press Undo again.')) return;
    _changed();
  }

  bool _try(VoidCallback write, [String? sentence]) {
    try {
      write();
      return true;
    } catch (_) {
      if (sentence != null) {
        error = sentence;
        notifyListeners();
      }
      return false;
    }
  }

  void _changed({({MeetingBookmark note, Map<String, Object?> saved})? gone}) {
    removed = gone;
    error = null;
    notes = _folder == null ? const [] : [for (final n in readMeetingBookmarks(_folder!).reversed) if (n.id != _draft) n];
    notifyListeners();
  }
}

bool get _apple => defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;

/// Ctrl+M. A Mac minimises the window on Cmd+M, so there it is with Shift.
String get markKeys => _apple ? '⌘⇧M' : 'Ctrl+M';

Map<ShortcutActivator, VoidCallback> markShortcuts(VoidCallback mark) => {
      if (_apple) ...{
        const SingleActivator(LogicalKeyboardKey.keyM, meta: true, shift: true, includeRepeats: false): mark,
        const SingleActivator(LogicalKeyboardKey.keyM, control: true, shift: true, includeRepeats: false): mark,
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true, includeRepeats: false): mark, // what it was before
      } else ...{
        const SingleActivator(LogicalKeyboardKey.keyM, control: true, includeRepeats: false): mark,
        const SingleActivator(LogicalKeyboardKey.keyB, control: true, includeRepeats: false): mark, // what it was before
      },
    };

/// A bookmark holds [bookmarkNoteLimit] characters; a longer paste is cut there, never refused.
final _limit = TextInputFormatter.withFunction((old, now) {
  if (now.text.length <= bookmarkNoteLimit) return now;
  var end = bookmarkNoteLimit;
  if (now.text.codeUnitAt(end - 1) & 0xFC00 == 0xD800) end--; // not half an emoji
  return TextEditingValue(text: now.text.substring(0, end), selection: TextSelection.collapsed(offset: end));
});

/// Enter saves, Shift+Enter makes a new line, and no other shortcut of the app runs from here:
/// Ctrl+R in the middle of a sentence would stop the recording.
class _NoteInput extends StatelessWidget {
  const _NoteInput({required this.text, required this.onEnter, this.focus, this.onLeave, this.onMark, this.label, this.autofocus = false, this.minLines = 1, this.maxLines = 4});
  final TextEditingController text;
  final VoidCallback onEnter;
  final VoidCallback? onLeave, onMark;
  final FocusNode? focus;
  final String? label;
  final bool autofocus;
  final int minLines, maxLines;

  void _newLine() {
    final v = text.value, at = v.selection;
    if (!at.isValid || v.text.length >= bookmarkNoteLimit) return;
    text.value = TextEditingValue(text: v.text.replaceRange(at.start, at.end, '\n'), selection: TextSelection.collapsed(offset: at.start + 1));
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, _) => HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed
            ? KeyEventResult.skipRemainingHandlers
            : KeyEventResult.ignored,
        child: DefaultTextEditingShortcuts( // inside the stop above, so Ctrl+A, Ctrl+V and Ctrl+Z still edit
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter, shift: true): _newLine,
              const SingleActivator(LogicalKeyboardKey.numpadEnter, shift: true): _newLine,
              const SingleActivator(LogicalKeyboardKey.escape): ?onLeave,
              if (onMark != null) ...markShortcuts(onMark!),
            },
            child: TextField(
              controller: text,
              focusNode: focus,
              autofocus: autofocus,
              minLines: minLines,
              maxLines: maxLines,
              // Not the multiline keyboard: its Enter key only makes new lines.
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.done,
              textCapitalization: TextCapitalization.sentences,
              inputFormatters: [_limit],
              onEditingComplete: onEnter, // and the field keeps the keyboard for the next note
              // A click elsewhere gives the keyboard back to the screen; a tap on a phone keeps it open.
              onTapOutside: (e) {
                if (e.kind == PointerDeviceKind.mouse) onLeave?.call();
              },
              decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
              buildCounter: (_, {required currentLength, required isFocused, required maxLength}) =>
                  currentLength < bookmarkNoteLimit - 100 ? null : Text('$currentLength of $bookmarkNoteLimit letters'),
            ),
          ),
        ),
      );
}

/// "Type a note" and Add.
class LiveNoteField extends StatefulWidget {
  const LiveNoteField({super.key, required this.notes, required this.onMark, this.maxLines = 4});
  final LiveNotes notes;
  final VoidCallback onMark;
  final int maxLines;
  @override
  State<LiveNoteField> createState() => _LiveNoteFieldState();
}

class _LiveNoteFieldState extends State<LiveNoteField> {
  final focus = FocusNode();

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  void _add() {
    widget.notes.add();
    focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final notes = widget.notes, scheme = Theme.of(context).colorScheme;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListenableBuilder(
        listenable: notes,
        builder: (_, _) => notes.error == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Semantics(liveRegion: true, child: Text(notes.error!, style: TextStyle(color: scheme.error))),
              ),
      ),
      TextFieldTapRegion( // Add belongs to the field: pressing it keeps the keyboard open
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: _NoteInput(
              text: notes.text,
              focus: focus,
              label: 'Type a note',
              maxLines: widget.maxLines,
              onEnter: _add,
              onLeave: () => focus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild),
              onMark: widget.onMark,
            ),
          ),
          const SizedBox(width: 8),
          ValueListenableBuilder(
            valueListenable: notes.text,
            builder: (_, value, _) => FilledButton.tonal(
              style: FilledButton.styleFrom(minimumSize: const Size(64, 48), padding: const EdgeInsets.symmetric(horizontal: 16)),
              onPressed: value.text.trim().isEmpty ? null : _add,
              child: const Text('Add'),
            ),
          ),
        ]),
      ),
    ]);
  }
}

/// The notes and marks so far, newest first, as part of a scrolling page.
/// [latest]: only that many until "Show all" is pressed, where the live text needs the room.
class LiveNoteList extends StatefulWidget {
  const LiveNoteList({super.key, required this.notes, this.latest});
  final LiveNotes notes;
  final int? latest;
  @override
  State<LiveNoteList> createState() => _LiveNoteListState();
}

class _LiveNoteListState extends State<LiveNoteList> {
  bool _all = false;

  Future<void> _edit(MeetingBookmark note) async {
    final notes = widget.notes, folder = notes.folder;
    if (folder == null) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false, // a tap beside it would throw the typing away
      builder: (_) => _NoteDialog(note: note, onSave: (words) => notes.edit(folder, note, words)),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.notes,
        builder: (context, _) {
          final notes = widget.notes, theme = Theme.of(context), gone = notes.removed;
          final quiet = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
          if (notes.notes.isEmpty && gone == null) {
            return SliverToBoxAdapter(
                child: widget.latest != null ? null : Text('Your notes appear here with their time in the recording.', style: quiet));
          }
          // A removed note leaves its place to Undo, so a slip of the finger is put right where it happened.
          final rows = <MeetingBookmark?>[...notes.notes];
          if (gone != null) {
            final at = rows.indexWhere((n) => n!.milliseconds < gone.note.milliseconds);
            rows.insert(at < 0 ? rows.length : at, null);
          }
          final latest = widget.latest, long = latest != null && rows.length > latest;
          final shown = long && !_all ? latest : rows.length;
          final list = SliverList.builder(
            itemCount: shown + (long ? 1 : 0),
            itemBuilder: (_, i) {
              if (i == shown) {
                return Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                    onPressed: () => setState(() => _all = !_all),
                    child: Text(_all ? 'Show fewer notes' : 'Show all ${notes.notes.length} notes'),
                  ),
                );
              }
              final note = rows[i];
              if (note == null) {
                return Semantics(
                  liveRegion: true,
                  child: Row(children: [
                    Expanded(child: Text('Note removed', style: quiet)),
                    TextButton(style: TextButton.styleFrom(minimumSize: const Size(0, 48)), onPressed: notes.undo, child: const Text('Undo')),
                  ]),
                );
              }
              return LiveNoteRow(key: ValueKey(note.id), note: note, onEdit: () => _edit(note), onRemove: () => notes.remove(note));
            },
          );
          if (latest == null) return list;
          return SliverMainAxisGroup(slivers: [
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(top: 8), child: Text('My notes', style: theme.textTheme.titleSmall))),
            list,
          ]);
        },
      );
}

class LiveNoteRow extends StatelessWidget {
  const LiveNoteRow({super.key, required this.note, required this.onEdit, required this.onRemove});
  final MeetingBookmark note;
  final VoidCallback onEdit, onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, at = clock(note.seconds), marked = note.note.isEmpty;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: InkWell(
          onTap: onEdit,
          excludeFromSemantics: true, // the Edit button beside it says the same
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(marked ? '$at · Marked' : at,
                  style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()])),
              Text(marked ? 'Add a note' : note.note,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: marked ? theme.textTheme.bodyMedium?.copyWith(color: scheme.primary) : theme.textTheme.bodyMedium),
            ]),
          ),
        ),
      ),
      IconButton(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const Icon(Icons.edit_outlined, size: 20),
          tooltip: marked ? 'Add a note at $at' : 'Edit the note at $at',
          onPressed: onEdit),
      IconButton(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const Icon(Icons.close, size: 20),
          tooltip: 'Remove the note at $at',
          onPressed: onRemove),
    ]);
  }
}

class _NoteDialog extends StatefulWidget {
  const _NoteDialog({required this.note, required this.onSave});
  final MeetingBookmark note;
  final bool Function(String words) onSave;
  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  late final text = TextEditingController(text: widget.note.note);
  bool failed = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void _save() {
    if (widget.onSave(text.text)) {
      Navigator.pop(context);
    } else {
      setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true, // a phone on its side with the keyboard open
        title: Text('Note at ${clock(widget.note.seconds)}'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 8), // the label sits on the border
            _NoteInput(text: text, onEnter: _save, label: 'Note', autofocus: true, minLines: 2, maxLines: 6),
            if (failed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Could not save the note. Free some space on this device, then press Save again.',
                    style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      );
}
