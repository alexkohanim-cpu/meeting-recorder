// Searching every meeting while someone types: the text to look through was prepared when each
// meeting was read (LibraryEntry.searchText), a query runs once, and in short turns so typing never waits.
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/library_index.dart';
import '../engine/library_search.dart';

/// The search over the library: [hits] is null while nothing is searched for.
class LibrarySearch extends ChangeNotifier {
  final field = TextEditingController();
  final focus = FocusNode();

  /// Someone is searching: the field has the keyboard or holds text.
  final active = ValueNotifier<bool>(false);
  LibrarySearch() {
    void look() => active.value = focus.hasFocus || field.text.isNotEmpty;
    focus.addListener(look);
    field.addListener(look);
  }

  List<LibraryEntry> _entries = const [];
  Timer? _typing;
  int _run = 0;
  bool _disposed = false;

  List<SearchHit>? hits;

  /// What [hits] are for: the text in the field may be newer.
  String query = '';

  static const wait = Duration(milliseconds: 150);

  set entries(List<LibraryEntry> value) {
    if (identical(value, _entries)) return;
    _entries = value;
    if (field.text.trim().isNotEmpty && !(_typing?.isActive ?? false)) unawaited(_search());
  }

  void typed(String text) {
    _typing?.cancel();
    if (text.trim().isEmpty) return _none();
    _typing = Timer(wait, _search);
  }

  /// Search at once, for Enter pressed right after the last letter.
  Future<void> now() async {
    _typing?.cancel();
    if (field.text.trim().isNotEmpty) await _search();
  }

  void clear() {
    field.clear();
    _typing?.cancel();
    _none();
  }

  void _none() {
    _run++;
    if (hits == null) return;
    hits = null;
    query = '';
    notifyListeners();
  }

  Future<void> _search() async {
    final run = ++_run, text = field.text.trim(), words = searchWords(text);
    final found = <SearchHit>[];
    final turn = Stopwatch()..start();
    for (final entry in _entries) {
      final hit = findIn(entry, words);
      if (hit != null) found.add(hit);
      if (turn.elapsedMilliseconds < 6) continue;
      await Future<void>.delayed(Duration.zero); // let the window draw and take the next key
      if (run != _run || _disposed) return;
      turn.reset();
    }
    hits = found;
    query = text;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _typing?.cancel();
    field.dispose();
    focus.dispose();
    active.dispose();
    super.dispose();
  }
}

/// The search field, and under it how many meetings were found.
class LibrarySearchField extends StatelessWidget {
  const LibrarySearchField({super.key, required this.search, this.onOpen});
  final LibrarySearch search;
  final ValueChanged<SearchHit>? onOpen; // Enter opens the first one found

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): search.clear},
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: search.field,
          builder: (_, value, _) => TextField(
            controller: search.field,
            focusNode: search.focus,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              suffixIcon: value.text.isEmpty
                  ? null
                  : IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close), onPressed: search.clear),
              hintText: 'Search all meetings',
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: search.typed,
            onSubmitted: (text) async {
              if (search.query != text.trim()) await search.now();
              final first = search.hits?.firstOrNull;
              if (first != null && search.query == text.trim()) onOpen?.call(first);
            },
          ),
        ),
        ListenableBuilder(
          listenable: search,
          builder: (_, _) {
            final hits = search.hits;
            if (hits == null) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  hits.isEmpty
                      ? 'Nothing matches "${search.query}". Try one word or a name.'
                      : '${hits.length} ${hits.length == 1 ? 'meeting' : 'meetings'}',
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            );
          },
        ),
      ]),
    );
  }
}
