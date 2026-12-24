// What the library search finds in one meeting. No Flutter here.
import 'library_index.dart';

/// A meeting a search found, with the sentence that has the words (null when only its title, people
/// or date do).
class SearchHit {
  const SearchHit(this.entry, {this.text, this.seconds, this.speaker, this.found});
  final LibraryEntry entry;
  final String? text;
  final double? seconds; // when it was said; null for a line of the summary
  final String? speaker;

  /// The words as they were said, from the first one looked for to the last: "room needs a projector"
  /// for "room projector", so the transcript can open at this very place.
  final String? found;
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
      found: _span(sentence, words),
      seconds: (best['start'] as num?)?.toDouble(),
      speaker: entry.people.isEmpty ? null : m.nameOf((best['spk'] as num).toInt()));
}

String _span(String sentence, List<String> words) {
  final lower = sentence.toLowerCase(), phrase = words.join(' ');
  if (lower.length != sentence.length) return phrase;
  var from = lower.indexOf(phrase), to = from + phrase.length;
  if (from < 0) {
    from = sentence.length;
    to = 0;
    for (final word in words) {
      final at = lower.indexOf(word);
      if (at < 0) continue;
      if (at < from) from = at;
      if (at + word.length > to) to = at + word.length;
    }
  }
  return sentence.substring(from, to);
}
