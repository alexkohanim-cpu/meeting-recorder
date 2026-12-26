// The live preview's text while recording. Hours of one person talking used to become one paragraph
// that was laid out again with every sentence; paragraphs now end, and only recent text is kept
// (the transcript has all of it).
import 'preview.dart';

class PreviewText {
  PreviewText({this.longest = 600, this.most = 400});
  final int longest; // characters in a paragraph before the same speaker gets a new one
  final int most; // paragraphs kept
  final lines = <PreviewLine>[];

  void add(PreviewLine line) {
    final last = lines.isEmpty ? null : lines.last;
    if (last != null && line.name != null && last.name == line.name && last.text.length < longest) {
      lines[lines.length - 1] = PreviewLine('${last.text} ${line.text}', line.name); // same person carrying on
    } else {
      lines.add(line);
    }
    if (lines.length > most) lines.removeRange(0, lines.length - most);
  }

  void clear() => lines.clear();
}
