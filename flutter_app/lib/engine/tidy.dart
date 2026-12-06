// Short bits (tidy.py): the one- and two-word scraps ("so", "but", "yeah") that land on the wrong
// speaker. tidyMoves gives a scrap back to the person talking on both sides of it; layout shows a
// short reply inside the passage it answers. Same rules and numbers as tidy.py.
import 'pyjson.dart';

const mostWords = 2;
const gap = 3.0; // seconds of quiet allowed on each side of a scrap

const replies = {
  'yeah', 'yes', 'yep', 'yup', 'yea', 'okay', 'ok', 'right', 'mhm', 'mm-hmm', 'uh-huh', 'hmm', 'sure', 'no', //
  'nope', 'exactly', 'true', 'cool', 'alright', 'oh', 'uh', 'um', 'mm', 'wow', 'great', 'good', 'nice', //
  'absolutely', 'correct', 'gotcha', 'perfect', 'yes.', 'thanks', 'totally',
};

String plain(String word) => pyStrip(pyLower(word), '.,?!;:"\'…-');

/// True for a stock reply such as "Yeah." or "Okay, yeah".
bool isReply(List<String> words) => words.isNotEmpty && words.every((w) => replies.contains(plain(w)));

/// [(first word, last word, speaker)] scraps to give back to the person talking around them.
/// turns and ranges come from turnsOf(words) and turnWords(words).
List<(int, int, int)> tidyMoves(List words, List<Map<String, dynamic>> turns, List<(int, int)> ranges) {
  final out = <(int, int, int)>[];
  for (var k = 1; k < turns.length - 1; k++) {
    final cur = turns[k], before = turns[k - 1], after = turns[k + 1];
    final (a, b) = ranges[k];
    if (b - a + 1 > mostWords || cur['spk'] == before['spk'] || after['spk'] != before['spk']) continue;
    if ((cur['start'] as num) - (before['end'] as num) > gap || (after['start'] as num) - (cur['end'] as num) > gap) {
      continue;
    }
    if (b > a && isReply([for (var i = a; i <= b; i++) (words[i] as Map)['w'] as String])) {
      continue; // "Okay, yeah" is more often a real answer
    }
    out.add((a, b, (before['spk'] as num).toInt()));
  }
  return out;
}

/// For reading, one of "new", "aside" or "continue" per turn.
List<String> layout(List turns) {
  final out = <String>[];
  int? main; // the turn the current paragraph belongs to
  for (var k = 0; k < turns.length; k++) {
    final t = turns[k] as Map;
    final prev = k > 0 ? turns[k - 1] as Map : null;
    var how = 'new';
    if (prev != null && main != null) {
      final near = (t['start'] as num) - (prev['end'] as num) <= gap;
      final words = pySplit(t['text'] as String);
      final mainSpk = (turns[main] as Map)['spk'];
      if (near && words.length <= mostWords && t['spk'] != mainSpk && isReply(words)) {
        how = 'aside';
      } else if (near && out.last == 'aside' && t['spk'] == mainSpk) {
        how = 'continue';
      }
    }
    if (how == 'new') main = k;
    out.add(how);
  }
  return out;
}
