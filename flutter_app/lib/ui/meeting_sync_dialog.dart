import 'package:material_ui/material_ui.dart';

import '../sync/meeting_sync_controller.dart';

Future<void> showMeetingSync(BuildContext context, MeetingSyncController sync) =>
    showDialog<void>(context: context, builder: (_) => _MeetingSyncDialog(sync));

class _MeetingSyncDialog extends StatelessWidget {
  const _MeetingSyncDialog(this.sync);
  final MeetingSyncController sync;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: sync,
        builder: (context, _) {
          final last = sync.last;
          final error = sync.error;
          final account = sync.account ?? sync.signedInAccount;
          return AlertDialog(
            title: const Text('Sync meetings'),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 380,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Keep this device’s recordings, transcripts, and attached files in your Google Drive. '
                        'Turn on sync with the same account on every device.'),
                    if (account != null) ...[
                      const SizedBox(height: 12),
                      SelectableText(account),
                    ],
                    const SizedBox(height: 12),
                    if (sync.enabled)
                      const Text('Sync runs while Meeting Recorder is open. Conflicting edits are kept as separate copies.')
                    else
                      const Text('Turning this on uploads existing meetings, including their audio, transcript edits, and attached files. '
                          'Use an account authorized to store these recordings.'),
                    if (sync.busy) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(semanticsLabel: 'Meeting sync in progress'),
                    ],
                    if (last != null && !sync.busy) ...[
                      const SizedBox(height: 12),
                      Text('Last sync: ${last.uploaded} uploaded, ${last.downloaded} downloaded.'
                          '${last.conflicts == 0 ? '' : ' ${last.conflicts} conflicting copies kept.'}'
                          '${last.deferred == 0 ? '' : ' ${last.deferred} in use and skipped.'}'),
                      if (last.attachmentsUploaded + last.attachmentsDownloaded + last.attachmentsPending + last.attachmentsUnverified > 0)
                        Text('Attachments: ${last.attachmentsUploaded} uploaded, ${last.attachmentsDownloaded} downloaded.'
                            '${last.attachmentsPending == 0 ? '' : ' ${last.attachmentsPending} pending. Sync again to retry.'}'
                            '${last.attachmentsUnverified == 0 ? '' : ' ${last.attachmentsUnverified} failed the file check. The original remains on the device that attached it.'}'),
                    ],
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
              if (sync.enabled)
                TextButton(onPressed: sync.busy ? null : sync.disable, child: const Text('Turn off sync')),
              if (sync.signedInAccount == null)
                FilledButton(onPressed: sync.busy ? null : sync.signIn, child: const Text('Sign in to Google Drive'))
              else if (sync.enabled)
                FilledButton(onPressed: sync.busy ? null : sync.syncNow, child: const Text('Sync now'))
              else
                FilledButton(onPressed: sync.busy ? null : sync.enable, child: const Text('Turn on meeting sync')),
            ],
          );
        },
      );
}
