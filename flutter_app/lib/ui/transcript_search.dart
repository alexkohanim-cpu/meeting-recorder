// Finding words in the open transcript: where they are, which one is shown, and the bar to step through them.
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Letters [start] to [end] of passage number [passage].
typedef TranscriptMatch = ({int passage, int start, int end});

/// Every place [query] is said, in order. Capitals, extra spaces and the kind of apostrophe do not matter.
List<TranscriptMatch> findPhrase(List<String> passages, String query) {
  final words = query.trim();
  if (words.isEmpty) return const [];
  final pattern = RegExp(
    words
        .split(RegExp(r'\s+'))
        .map((word) => RegExp.escape(word).replaceAll(RegExp("['’]"), "['’]"))
        .join(r'\s+'),
    caseSensitive: false,
    unicode: true,
  );
  return [
    for (var i = 0; i < passages.length; i++)
      for (final match in pattern.allMatches(passages[i])) (passage: i, start: match.start, end: match.end),
  ];
}

/// The search over one transcript. [onShow] brings the current match on screen.
class TranscriptSearch extends ChangeNotifier {
  TranscriptSearch({required this.onShow});

  final void Function(TranscriptMatch match) onShow;
  final field = TextEditingController();
  final focus = FocusNode(debugLabel: 'find in transcript');
  bool open = false;
  List<TranscriptMatch> matches = const [];
  int current = -1;
  List<String> _passages = const [];
  Map<int, List<TranscriptMatch>> _byPassage = const {};
  String _searched = '';
  Timer? _typing;

  TranscriptMatch? get match => current < 0 ? null : matches[current];
  List<TranscriptMatch> inPassage(int passage) => _byPassage[passage] ?? const [];

  /// "3 of 17", for the bar and for screen readers.
  String get count => _searched.isEmpty
      ? ''
      : matches.isEmpty
      ? 'Not found'
      : '${current + 1} of ${matches.length}';

  /// The transcript to look in. After a correction the search stays on the match it was showing.
  set passages(List<String> value) {
    if (listEquals(value, _passages)) return;
    _passages = value;
    if (_searched.isEmpty) return;
    final was = match;
    _find();
    if (was != null && matches.isNotEmpty) current = _firstFrom(was.passage, was.start);
  }

  void start({String? text, int from = 0}) {
    open = true;
    if (text != null) field.text = text;
    field.selection = TextSelection(baseOffset: 0, extentOffset: field.text.length);
    if (field.text.trim() != _searched) {
      search(from);
    } else {
      notifyListeners();
    }
  }

  void close() {
    _typing?.cancel();
    open = false;
    _searched = '';
    _find();
    notifyListeners();
  }

  /// A long transcript is searched when the typing pauses, not on every key.
  void typed(int fromPassage) {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 150), () => search(fromPassage));
  }

  /// Search now and show the first match at or after [fromPassage], what is being read.
  void search([int fromPassage = 0]) {
    _typing?.cancel();
    _searched = field.text.trim();
    _find();
    if (matches.isNotEmpty) current = _firstFrom(fromPassage, 0);
    notifyListeners();
    if (match case final match?) onShow(match);
  }

  void step(int by) {
    if (field.text.trim() != _searched) return search(match?.passage ?? 0);
    if (matches.isEmpty) return;
    current = (current + by) % matches.length;
    notifyListeners();
    onShow(match!);
  }

  void _find() {
    matches = findPhrase(_passages, _searched);
    current = -1;
    _byPassage = {};
    for (final match in matches) {
      (_byPassage[match.passage] ??= []).add(match);
    }
  }

  int _firstFrom(int passage, int start) {
    final at = matches.indexWhere((m) => m.passage > passage || m.passage == passage && m.start >= start);
    return at < 0 ? 0 : at;
  }

  @override
  void dispose() {
    _typing?.cancel();
    field.dispose();
    focus.dispose();
    super.dispose();
  }
}

class TranscriptSearchBar extends StatelessWidget {
  const TranscriptSearchBar({super.key, required this.search, required this.readingFrom, required this.onClose});
  final TranscriptSearch search;

  /// The passage at the top of the screen: a new search starts there.
  final int Function() readingFrom;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    void next() => search.step(1);
    void previous() => search.step(-1);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): next,
        const SingleActivator(LogicalKeyboardKey.enter, shift: true): previous,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): next,
        const SingleActivator(LogicalKeyboardKey.arrowDown): next,
        const SingleActivator(LogicalKeyboardKey.arrowUp): previous,
        const SingleActivator(LogicalKeyboardKey.escape): onClose,
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 12, 8),
        child: ListenableBuilder(
          listenable: search,
          builder: (context, _) => LayoutBuilder(builder: (context, size) {
            final none = search.matches.isEmpty;
            final field = Expanded(
              child: TextField(
                controller: search.field,
                focusNode: search.focus,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Find in transcript',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => search.typed(readingFrom()),
                onEditingComplete: next, // the phone keyboard's search key; the field keeps the keyboard
              ),
            );
            final close = IconButton(tooltip: 'Close search', icon: const Icon(Icons.close), onPressed: onClose);
            final count = Semantics(liveRegion: true, container: true, child: Text(search.count));
            final steps = [
              IconButton(tooltip: 'Previous match', icon: const Icon(Icons.keyboard_arrow_up), onPressed: none ? null : previous),
              IconButton(tooltip: 'Next match', icon: const Icon(Icons.keyboard_arrow_down), onPressed: none ? null : next),
            ];
            if (size.maxWidth >= MediaQuery.textScalerOf(context).scale(460)) {
              return Row(children: [field, const SizedBox(width: 12), count, ...steps, close]);
            }
            return Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [field, close]),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [Flexible(child: count), ...steps]),
            ]);
          }),
        ),
      ),
    );
  }
}
