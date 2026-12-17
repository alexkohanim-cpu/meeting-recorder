import 'package:material_ui/material_ui.dart';

import '../engine/dates.dart';
import '../sync/meeting_activity.dart';
import '../sync/meeting_sync_controller.dart';

class _TransferRow extends StatelessWidget {
  const _TransferRow(this.label, this.icon, this.transfer);
  final String label;
  final IconData icon;
  final MeetingTransfer transfer;

  @override
  Widget build(BuildContext context) {
    final count = transfer.meetings;
    final files = transfer.attachments;
    final items = [
      if (count > 0) '$count meeting${count == 1 ? '' : 's'}',
      if (files > 0) '$files attachment${files == 1 ? '' : 's'}',
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
      title: Text('$label · ${items.join(', ')}'),
      subtitle: Text(whenText(transfer.at)),
    );
  }
}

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
        title: Text(sync.enabled ? sync.status : 'Sync meetings'),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Sync recordings, transcripts, titles, summaries and attachments with Google Drive. '
                  'Turn on sync with the same account on every device.',
                ),
                if (account != null) ...[const SizedBox(height: 12), SelectableText(account)],
                const SizedBox(height: 12),
                if (sync.enabled)
                  const Text(
                    'Checks automatically after edits, when you return and every 10 minutes while open. Conflicting edits stay in separate copies.',
                  )
                else
                  const Text(
                    'Turning this on uploads existing meetings, including their audio, transcript edits, and attached files. '
                    'Use an account authorized to store these recordings.',
                  ),
                if (sync.busy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(semanticsLabel: 'Meeting sync in progress'),
                  if (sync.progress case final progress?)
                    Text(
                      [
                        if (progress.uploaded > 0) '${progress.uploaded} uploaded',
                        if (progress.downloaded > 0) '${progress.downloaded} downloaded',
                        if (progress.attachmentsUploaded > 0) 'Attachments sent: ${progress.attachmentsUploaded}',
                        if (progress.attachmentsDownloaded > 0)
                          'Attachments received: ${progress.attachmentsDownloaded}',
                      ].join(' · '),
                    ),
                ],
                if (sync.enabled) ...[
                  const SizedBox(height: 12),
                  if (sync.checkedAt case final time?)
                    Text('Last checked · ${whenText(time)}', style: Theme.of(context).textTheme.bodySmall),
                  if (sync.activity.sent case final sent?)
                    _TransferRow('Last upload', Icons.cloud_upload_outlined, sent),
                  if (sync.activity.received case final received?)
                    _TransferRow('Last download', Icons.cloud_download_outlined, received),
                ],
                if (sync.enabled && sync.conflicts > 0)
                  Text('Conflicting copies kept: ${sync.conflicts}. Review the marked recordings in your library.'),
                if (last != null && !sync.busy && error == null) ...[
                  if (last.deferred > 0)
                    Text('In use: ${last.deferred}. Close the meeting or finish recording to receive changes.'),
                  if (last.attachmentsPending > 0) Text('Attachments waiting to retry: ${last.attachmentsPending}.'),
                  if (last.attachmentsUnverified > 0)
                    Text(
                      'Attachments that failed verification: ${last.attachmentsUnverified}. Originals remain on the sending device.',
                    ),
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
          if (sync.enabled) TextButton(onPressed: sync.busy ? null : sync.disable, child: const Text('Turn off sync')),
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
