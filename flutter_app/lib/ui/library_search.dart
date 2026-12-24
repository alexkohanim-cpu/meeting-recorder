// Searching every meeting while someone types: the text to look through was prepared when each
// meeting was read (LibraryEntry.searchText), a query runs once, and in short turns so typing never waits.
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/library_index.dart';

/// A meeting a search found, with the sentence that has the words (null when only its title, people
/// or date do).
class SearchHit {
  const SearchHit(this.entry, {this.text, this.seconds, this.speaker});
  final LibraryEntry entry;
  final String? text;
  final double? seconds; // when it was said; null for a line of the summary
  final String? speaker;
}

List<String> searchWords(String query) =>
    query.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

final _sentences = RegExp(r'(?<=[.?!])\s+');

/// Every word has to be somewhere in the meeting. The sentence shown is the first one said with all
/// of them, else a summary line with all of them, else the first with the most of them.
SearchHit? findIn(LibraryEntry entry, List<String> words) {
  if (words.isEmpty || !words.every(entry.searchText.contains)) return null;
  int count(String text) {
    final lower = text.toLowerCase();
    return words.where(lower.contains).length;
  }

  final m = entry.meeting;
  Map<String, dynamic>? best;
  var most = 0;
  for (final turn in m.turns) {
    final n = count('${turn['text']}');
    if (n <= most) continue;
    best = turn;
    most = n;
    if (n == words.length) break;
  }
  if (most < words.length) {
    final line = entry.summary.where((s) => count(s) == words.length).firstOrNull;
    if (line != null) return SearchHit(entry, text: line);
    if (count('${m.title}\n${m.names.values.join('\n')}') == words.length) return SearchHit(entry);
  }
  if (best == null) {
    return SearchHit(entry, text: entry.summary.where((s) => count(s) > 0).firstOrNull);
  }
  var sentence = '', found = 0;
  for (final s in '${best['text']}'.split(_sentences)) {
    final n = count(s);
    if (n <= found) continue;
    sentence = s;
    found = n;
  }
  return SearchHit(entry,
      text: sentence,
      seconds: (best['start'] as num?)?.toDouble(),
      speaker: entry.people.isEmpty ? null : m.nameOf((best['spk'] as num).toInt()));
}

/// The search over the library: [hits] is null while nothing is searched for.
class LibrarySearch extends ChangeNotifier {
  final field = TextEditingController();
  final focus = FocusNode();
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
    super.dispose();
  }
}

/// The search field, and under it how many meetings were found.
class LibrarySearchField extends StatelessWidget {
  const LibrarySearchField({super.key, required this.search});
  final LibrarySearch search;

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
