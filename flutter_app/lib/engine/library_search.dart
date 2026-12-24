// What the library search finds in one meeting. No Flutter here.
import 'library_index.dart';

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
