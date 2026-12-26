import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../engine/bookmarks.dart';
import '../engine/library.dart' show clock;
import '../engine/meeting_attachments.dart';
import '../engine/plain_error.dart';
import 'paths.dart' show onMobile;

Future<void> showMeetingAttachments(
  BuildContext context, {
  required String folder,
  required bool Function() canEdit,
  required VoidCallback onChanged,
  String? bookmarkId,
}) => showDialog<void>(
  context: context,
  builder: (_) => _AttachmentsDialog(
    folder: folder,
    canEdit: canEdit,
    onChanged: onChanged,
    bookmarkId: bookmarkId,
  ),
);

class MeetingAttachmentsButton extends StatelessWidget {
  const MeetingAttachmentsButton({
    super.key,
    required this.folder,
    required this.canEdit,
    required this.onChanged,
  });

  final String folder;
  final bool Function() canEdit;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.attach_file, size: 18),
    label: const Text('Add or open files'),
    onPressed: () => showMeetingAttachments(
      context,
      folder: folder,
      canEdit: canEdit,
      onChanged: onChanged,
    ),
  );
}

class _AttachmentsDialog extends StatefulWidget {
  const _AttachmentsDialog({
    required this.folder,
    required this.canEdit,
    required this.onChanged,
    this.bookmarkId,
  });

  final String folder;
  final bool Function() canEdit;
  final VoidCallback onChanged;
  final String? bookmarkId;

  @override
  State<_AttachmentsDialog> createState() => _AttachmentsDialogState();
}

class _AttachmentsDialogState extends State<_AttachmentsDialog> {
  bool _busy = false;
  String? _message;

  Future<void> _add() async {
    if (_busy || !widget.canEdit()) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final picked = await FilePicker.pickFiles(
        dialogTitle: 'Choose a file for this meeting',
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'png', 'jpg', 'jpeg', 'txt'],
      );
      if (!mounted || picked.isEmpty) return;
      final item = picked.single;
      final path = item.path;
      if (path == null) {
        throw const FormatException('Choose a file available on this device.');
      }
      if (!widget.canEdit()) {
        throw PlainError(
          'This meeting is being worked on. Add the file when that is done.',
        );
      }
      await addMeetingAttachment(
        widget.folder,
        File(path),
        displayName: item.name,
        bookmarkId: widget.bookmarkId,
        canCommit: () => mounted && widget.canEdit(),
      );
      if (mounted) widget.onChanged();
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (error) {
      final problem = plainError('The file was not added.', error);
      if (mounted) setState(() => _message = problem);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open(MeetingAttachment attachment, BuildContext anchor) async {
    try {
      final file = meetingAttachmentFile(widget.folder, attachment);
      if (!await verifyMeetingAttachment(file, attachment)) {
        if (mounted) {
          setState(
            () => _message = 'This copy is damaged or incomplete. Sync again, or add the file once more.',
          );
        }
        return;
      }
      if (!mounted ||
          !anchor.mounted ||
          !readMeetingAttachments(widget.folder).any(
            (item) => item.id == attachment.id && item.hash == attachment.hash,
          )) {
        return;
      }
      if (onMobile) {
        final box = anchor.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, mimeType: attachment.mimeType)],
            fileNameOverrides: [attachment.displayName],
            sharePositionOrigin: box == null
                ? null
                : box.localToGlobal(Offset.zero) & box.size,
          ),
        );
      } else if (!await launchUrl(
        Uri.file(file.path),
        mode: LaunchMode.externalApplication,
      )) {
        if (mounted) setState(() => _message = _notOpened);
      }
    } catch (_) {
      if (mounted) setState(() => _message = _notOpened);
    }
  }

  static const _notOpened = 'The file did not open. Install an app for this kind of file, then try again.';

  Future<void> _remove(MeetingAttachment item) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Remove this file?'),
        content: Text('Remove “${item.displayName}” from this meeting?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (remove != true || !mounted || !widget.canEdit()) return;
    try {
      removeMeetingAttachment(widget.folder, item.id);
      setState(() => _message = null);
      widget.onChanged();
    } catch (error) {
      setState(() => _message = plainError('The file was not removed.', error));
    }
  }

  bool _local(MeetingAttachment attachment) {
    try {
      return meetingAttachmentFile(widget.folder, attachment).existsSync();
    } on StateError {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bookmark = widget.bookmarkId;
    final attachments = readMeetingAttachments(widget.folder).where(
      (attachment) => bookmark == null || attachment.bookmarkId == bookmark,
    );
    final canEdit = widget.canEdit() && !_busy;
    final bookmarkTimes = <String, String>{};
    try {
      for (final item in readMeetingBookmarks(widget.folder)) {
        bookmarkTimes[item.id] = clock(item.seconds);
      }
    } catch (_) {
      // Existing meeting-wide attachments are still accessible.
    }

    return AlertDialog(
      title: const Text('Files'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (bookmarkTimes[bookmark] case final time?) Text('Note at $time'),
              if (attachments.isEmpty) const Text('No files yet.'),
              for (final item in attachments)
                Builder(
                  builder: (context) {
                    final available = _local(item);
                    final time = bookmarkTimes[item.bookmarkId];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        item.mimeType.startsWith('image/')
                            ? Icons.image_outlined
                            : Icons.description_outlined,
                      ),
                      title: Text(item.displayName),
                      subtitle: !available
                          ? const Text('Not downloaded on this device')
                          : bookmark == null && time != null
                          ? Text('Note at $time')
                          : null,
                      onTap: available ? () => _open(item, context) : null,
                      trailing: canEdit
                          ? IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: 'Remove ${item.displayName}',
                              onPressed: () => _remove(item),
                            )
                          : null,
                    );
                  },
                ),
              const SizedBox(height: 10),
              const Text(
                'Files are copied into this meeting and included when meeting sync is on.',
              ),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(liveRegion: true, child: Text(_message!)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton.icon(
          onPressed: canEdit ? _add : null,
          icon: const Icon(Icons.add),
          label: Text(_busy ? 'Copying…' : 'Add a file'),
        ),
      ],
    );
  }
}
