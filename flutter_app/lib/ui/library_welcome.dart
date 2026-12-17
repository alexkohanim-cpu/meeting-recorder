import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'paths.dart';

/// Keep primary actions discoverable even before the first download.
class LibraryWelcome extends StatelessWidget {
  const LibraryWelcome({super.key, required this.empty, this.onImport, this.onSync});
  final bool empty;
  final VoidCallback? onImport, onSync;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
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
                    empty ? 'Your meeting library' : 'Choose a meeting',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall,
                  ),
                  if (!compact) ...[
                    const SizedBox(height: 8),
                    Text(
                      empty
                          ? 'Record a conversation or import audio to get a transcript and a summary on this device.'
                          : 'Open a recording to review its summary, transcript and files.',
                      style: theme.textTheme.bodyLarge?.copyWith(color: colors.onSurfaceVariant),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 20),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: onImport,
                        icon: const Icon(Icons.audio_file_outlined),
                        label: const Text('Import audio'),
                      ),
                      if (onSync != null)
                        FilledButton.tonalIcon(
                          onPressed: onSync,
                          icon: const Icon(Icons.cloud_sync_outlined),
                          label: const Text('Sync meetings'),
                        ),
                    ],
                  ),
                  if (!onMobile) ...[
                    const SizedBox(height: 20),
                    Text(
                      'Start or stop recording with $shortcut',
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
