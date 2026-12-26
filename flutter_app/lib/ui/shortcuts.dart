// The keys worth knowing, in one small window.
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'live_notes.dart' show markKeys;

Future<void> showShortcuts(BuildContext context) {
  final ctrl = Platform.isMacOS ? '⌘' : 'Ctrl+';
  final places = {
    'Anywhere': [('${ctrl}R', 'Record, or stop and transcribe'), ('${ctrl}K', 'Search all meetings')],
    'In a meeting': [
      ('${ctrl}F', 'Find words in the transcript'),
      ('Space', 'Play or pause'),
      ('← →', 'Back or forward 10 seconds'),
    ],
    'In “Who says this?”': [('1 to 9', 'Choose that answer'), ('Space', 'Play it again')],
    'While recording': [(markKeys, 'Mark this moment'), ('Enter', 'Add the note you typed')],
  };
  return showDialog<void>(
    context: context,
    builder: (dialog) {
      final theme = Theme.of(dialog);
      return AlertDialog(
        scrollable: true,
        title: const Text('Keyboard shortcuts'),
        content: SizedBox(
          width: 380,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final MapEntry(key: place, value: keys) in places.entries) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 4),
                  child: Semantics(header: true, child: Text(place, style: theme.textTheme.titleSmall)),
                ),
                for (final (key, what) in keys)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(child: Text(what)),
                        const SizedBox(width: 16),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(color: theme.colorScheme.outlineVariant),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            child: Text(key, style: theme.textTheme.bodySmall),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close'))],
      );
    },
  );
}
