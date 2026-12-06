// Names list… (app.show_names): the participant names used for spelling names heard in introductions
// and offered when typing a name. Imported from a plain list, a roster or a Teams/Zoom attendance
// report; kept in staff-names.json in the voice library folder, so it syncs with the voices.
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import '../engine/names_list.dart';
import '../engine/voices.dart' as voices;
import '../sync/voice_sync.dart';

class NamesDialog extends StatefulWidget {
  const NamesDialog({super.key});
  @override
  State<NamesDialog> createState() => _NamesDialogState();
}

class _NamesDialogState extends State<NamesDialog> {
  String? message;

  @override
  void dispose() {
    VoiceSync.instance.soon(); // any edits reach the other devices
    super.dispose();
  }

  Future<void> addFile() async {
    final picked = await FilePicker.pickFiles(
        dialogTitle: 'Choose a list of names', type: FileType.custom, allowedExtensions: ['txt', 'csv', 'tsv']);
    final paths = [for (final f in picked) if (f.path != null) f.path!];
    if (paths.isEmpty) return;
    final notes = <String>[];
    for (final path in paths) {
      try {
        final names = parseNames(decodeText(File(path).readAsBytesSync()),
            csvLike: p.extension(path).toLowerCase() == '.csv');
        final fresh = addNames(names, p.basename(path));
        notes.add('${p.basename(path)}: ${names.length} name${names.length == 1 ? '' : 's'}, $fresh new');
      } catch (e) {
        notes.add('${p.basename(path)}: could not read it ($e)');
      }
    }
    setState(() => message = notes.join('\n'));
  }

  @override
  Widget build(BuildContext context) {
    final names = voices.staffNames();
    final small = Theme.of(context).textTheme.bodySmall;
    return AlertDialog(
      title: const Text('Names list'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            'Full names of the people in your meetings. When someone says "I\'m Jordan", a speaker gets the '
            'one matching full name, spelled right; typing a name also offers these. Add a plain list (one name '
            'per line), a roster, or a Teams or Zoom attendance report (.txt, .csv). Names stay on this device '
            'and sync with the voice library.',
            style: small,
          ),
          const SizedBox(height: 8),
          Flexible(
            child: names.isEmpty
                ? const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No names yet.'))
                : ListView(shrinkWrap: true, children: [
                    for (final n in names)
                      ListTile(
                        dense: true,
                        title: Text(n),
                        trailing: IconButton(
                          tooltip: 'Remove',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(
                              () => voices.saveStaffNames(names.where((x) => x != n), 'edited')),
                        ),
                      ),
                  ]),
          ),
          if (message != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(message!, style: small)),
        ]),
      ),
      actions: [
        if (names.isNotEmpty)
          TextButton(
            child: const Text('Clear all'),
            onPressed: () async {
              final yes = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: Text('Remove all ${names.length} names?'),
                  content: const Text('Voices and names already in meetings stay.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove all')),
                  ],
                ),
              );
              if (yes == true) setState(() => voices.saveStaffNames(const [], 'cleared'));
            },
          ),
        TextButton(onPressed: addFile, child: const Text('Add from a file…')),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}
