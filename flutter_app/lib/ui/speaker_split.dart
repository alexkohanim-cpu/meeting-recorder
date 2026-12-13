import 'package:material_ui/material_ui.dart';

import '../engine/library.dart';
import '../engine/naming.dart';

Future<List<SpeakerSplitPart>?> reviewSpeakerSplit(
  BuildContext context,
  Meeting meeting,
  List<SpeakerSplitWord> words, {
  void Function(double seconds)? play,
}) => showDialog<List<SpeakerSplitPart>>(
  context: context,
  builder: (_) => _SplitDialog(meeting, words, play: play),
);

class _SplitDialog extends StatefulWidget {
  const _SplitDialog(this.meeting, this.words, {this.play});

  final Meeting meeting;
  final List<SpeakerSplitWord> words;
  final void Function(double seconds)? play;

  @override
  State<_SplitDialog> createState() => _SplitDialogState();
}

class _SplitDialogState extends State<_SplitDialog> {
  static const addSpeaker = -2147483648;
  late final speakers = <int, String>{
    for (final id in widget.meeting.speakerOrder) id: widget.meeting.nameOf(id),
  };
  late final choices = <int, int?>{0: widget.words.first.speaker};
  var nextNew = -1;

  bool _ready(List<int> starts) {
    if (starts.length < 2 || choices.values.any((speaker) => speaker == null)) {
      return false;
    }
    for (var i = 1; i < starts.length; i++) {
      if (choices[starts[i]] == choices[starts[i - 1]]) return false;
    }
    return true;
  }

  void _setBoundary(int word, bool selected) {
    setState(() {
      if (selected) {
        choices[word] = null;
      } else {
        choices.remove(word);
      }
    });
  }

  void _chooseSpeaker(int start, int? speaker) {
    setState(() {
      if (speaker == addSpeaker) {
        final id = nextNew--;
        speakers[id] = 'New speaker ${-id}';
        speaker = id;
      }
      choices[start] = speaker;
    });
  }

  String _speakerLabel(int id, String name) {
    if (id < 0 || speakers.values.where((value) => value == name).length == 1) {
      return name;
    }
    return '$name (Speaker ${widget.meeting.speakerOrder.indexOf(id) + 1})';
  }

  @override
  Widget build(BuildContext context) {
    final starts = choices.keys.toList()..sort();
    final ready = _ready(starts);
    return AlertDialog(
      title: const Text('Split speaker passage'),
      scrollable: true,
      content: SizedBox(
        width: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Select the first word each time the speaker changes. Then choose who spoke each part.',
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(widget.words.first.text),
                for (var i = 1; i < widget.words.length; i++)
                  Tooltip(
                    message: 'Split before ${widget.words[i].text}',
                    child: FilterChip(
                      label: Text(widget.words[i].text),
                      selected: choices.containsKey(i),
                      onSelected: (selected) => _setBoundary(i, selected),
                    ),
                  ),
              ],
            ),
            const Divider(height: 24),
            for (var i = 0; i < starts.length; i++)
              _part(
                i,
                starts[i],
                i + 1 < starts.length ? starts[i + 1] : widget.words.length,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: ready
              ? () => Navigator.pop(context, [
                  for (final start in starts)
                    (firstWord: start, speaker: choices[start]!),
                ])
              : null,
          child: const Text('Save split'),
        ),
      ],
    );
  }

  Widget _part(int index, int start, int end) {
    final words = widget.words.sublist(start, end);
    final seconds = words.first.start.toDouble();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Part ${index + 1} · ${clock(seconds)}')),
              if (widget.play != null)
                IconButton(
                  tooltip: 'Play part ${index + 1}',
                  onPressed: () => widget.play!(seconds),
                  icon: const Icon(Icons.play_arrow),
                ),
            ],
          ),
          Text(words.map((word) => word.text).join(' ')),
          const SizedBox(height: 6),
          DropdownButton<int>(
            key: ValueKey(start),
            isExpanded: true,
            hint: const Text('Choose speaker'),
            value: choices[start],
            items: [
              for (final entry in speakers.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(_speakerLabel(entry.key, entry.value)),
                ),
              const DropdownMenuItem(
                value: addSpeaker,
                child: Text('Add an unnamed speaker'),
              ),
            ],
            onChanged: (speaker) => _chooseSpeaker(start, speaker),
          ),
        ],
      ),
    );
  }
}
