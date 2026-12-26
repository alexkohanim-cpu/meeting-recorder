import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'paths.dart';

/// What to do next: record, on a new computer; else open a meeting. Works before the first download.
class LibraryWelcome extends StatelessWidget {
  const LibraryWelcome({super.key, required this.empty, this.onRecord, this.onImport, this.onSync});
  final bool empty;
  final VoidCallback? onRecord, onImport, onSync;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final search = Platform.isMacOS ? '⌘K' : 'Ctrl+K';
    final shortcut = Platform.isMacOS ? '⌘R' : 'Ctrl+R';
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 460;
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 390),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!compact) ...[
                    CircleAvatar(
                      radius: 32,
                      backgroundColor: colors.primaryContainer,
                      child: Icon(Icons.graphic_eq, size: 32, color: colors.onPrimaryContainer),
                    ),
                    const SizedBox(height: 20),
                  ],
                  Text(
                    empty ? 'Record your first meeting' : 'Choose a meeting',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall,
                  ),
                  if (!compact) ...[
                    const SizedBox(height: 8),
                    Text(
                      empty
                          ? 'Press Record and talk. When you stop, the transcript and summary are written on this device.'
                          : 'Pick one from the list, or search for something that was said.',
                      style: theme.textTheme.bodyLarge?.copyWith(color: colors.onSurfaceVariant),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (empty) Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (onRecord != null)
                        FilledButton.icon(
                          onPressed: onRecord,
                          icon: const Icon(Icons.fiber_manual_record),
                          label: const Text('Record'),
                        ),
                      OutlinedButton.icon(
                        onPressed: onImport,
                        icon: const Icon(Icons.audio_file_outlined),
                        label: const Text('Transcribe a file'),
                      ),
                      if (onSync != null)
                        TextButton.icon(
                          onPressed: onSync,
                          icon: const Icon(Icons.cloud_sync_outlined),
                          label: const Text('Sync meetings'),
                        ),
                    ],
                  ),
                  if (!onMobile) ...[
                    const SizedBox(height: 20),
                    Text(
                      empty ? 'Start or stop recording with $shortcut' : 'Search all meetings with $search',
                      style: theme.textTheme.bodySmall,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
