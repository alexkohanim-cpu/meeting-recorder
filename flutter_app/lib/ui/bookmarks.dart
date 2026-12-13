import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../engine/bookmarks.dart';
import '../engine/library.dart' show clock;
import 'meeting_attachments.dart';

void _message(BuildContext context, String message, {SnackBarAction? action}) {
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message), action: action));
}

/// Recording controls save the audio offset immediately, before the recorder advances.
void captureLiveBookmark(
  BuildContext context,
  String folder,
  double seconds, {
  required bool Function() canEdit,
}) {
  try {
    final bookmark = addMeetingBookmark(folder, seconds);
    _message(
      context,
      'Bookmarked at ${clock(bookmark.seconds)}',
      action: SnackBarAction(
        label: 'Add note',
        onPressed: () async {
          if (!context.mounted || !canEdit()) return;
          final details = await _editDetails(
            context,
            bookmark.seconds,
            bookmark,
          );
          if (details == null || !context.mounted) return;
          if (!canEdit()) {
            _message(
              context,
              'Open Bookmarks after transcription to add your note.',
            );
            return;
          }
          try {
            editMeetingBookmark(
              folder,
              bookmark.id,
              note: details.$1,
              document: details.$2,
            );
          } catch (_) {
            _message(context, 'Could not save the bookmark note.');
          }
        },
      ),
    );
  } catch (_) {
    _message(context, 'Could not save the bookmark.');
  }
}

class BookmarksButton extends StatelessWidget {
  const BookmarksButton({
    super.key,
    required this.folder,
    required this.position,
    required this.canEdit,
    required this.onChanged,
    this.onJump,
  });

  final String folder;
  final double? Function() position;
  final bool Function() canEdit;
  final VoidCallback onChanged;
  final ValueChanged<double>? onJump;

  Future<void> _open(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _BookmarksDialog(
        folder: folder,
        position: position,
        canEdit: canEdit,
        onChanged: onChanged,
        onJump: onJump,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.bookmarks_outlined, size: 18),
    label: const Text('Bookmarks'),
    onPressed: () => _open(context),
  );
}

class _BookmarksDialog extends StatefulWidget {
  const _BookmarksDialog({
    required this.folder,
    required this.position,
    required this.canEdit,
    required this.onChanged,
    this.onJump,
  });

  final String folder;
  final double? Function() position;
  final bool Function() canEdit;
  final VoidCallback onChanged;
  final ValueChanged<double>? onJump;

  @override
  State<_BookmarksDialog> createState() => _BookmarksDialogState();
}

class _BookmarksDialogState extends State<_BookmarksDialog> {
  String? error;

  void _save(VoidCallback write) {
    if (!widget.canEdit()) {
      setState(
        () => error = 'Wait for the meeting to finish processing before editing bookmarks.',
      );
      return;
    }
    try {
      write();
    } catch (_) {
      setState(() => error = 'Could not save the bookmark change.');
      return;
    }
    widget.onChanged();
    setState(() => error = null);
  }

  Future<void> _edit({MeetingBookmark? bookmark}) async {
    final seconds = bookmark?.seconds ?? widget.position();
    if (seconds == null || !widget.canEdit()) return;
    final details = await _editDetails(context, seconds, bookmark);
    if (details == null || !mounted) return;
    _save(() {
      if (bookmark == null) {
        addMeetingBookmark(
          widget.folder,
          seconds,
          note: details.$1,
          document: details.$2,
        );
      } else {
        editMeetingBookmark(
          widget.folder,
          bookmark.id,
          note: details.$1,
          document: details.$2,
        );
      }
    });
  }

  Future<void> _openDocument(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The recorder can be installed without a handler for web links.
    }
    if (mounted) setState(() => error = 'Could not open the bookmark link.');
  }

  @override
  Widget build(BuildContext context) {
    String? readError;
    List<MeetingBookmark> bookmarks = [];
    try {
      bookmarks = readMeetingBookmarks(widget.folder);
    } catch (_) {
      readError = 'Could not read bookmarks for this meeting.';
    }
    final canEdit = widget.canEdit() && readError == null;
    return AlertDialog(
      title: const Text('Bookmarks'),
      content: SizedBox(
        width: 480,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: ListView(
            shrinkWrap: true,
            children: [
              if (error != null || readError != null) Text(error ?? readError!),
              if (bookmarks.isEmpty && readError == null)
                const Text('No bookmarks yet.'),
              for (final bookmark in bookmarks)
                ListTile(
                  leading: widget.onJump == null
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.play_circle_outline),
                          tooltip: 'Play from ${clock(bookmark.seconds)}',
                          onPressed: () {
                            Navigator.of(context).pop();
                            widget.onJump!(bookmark.seconds);
                          },
                        ),
                  title: Text(clock(bookmark.seconds)),
                  subtitle: bookmark.note.isEmpty ? null : Text(bookmark.note),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (bookmark.document case final uri?)
                        IconButton(
                          icon: const Icon(Icons.open_in_new),
                          tooltip: 'Open document link',
                          onPressed: () => _openDocument(uri),
                        ),
                      PopupMenuButton<String>(
                        tooltip: 'Bookmark options',
                        onSelected: (action) {
                          if (action == 'attachments') {
                            showMeetingAttachments(
                              context,
                              folder: widget.folder,
                              bookmarkId: bookmark.id,
                              canEdit: widget.canEdit,
                              onChanged: widget.onChanged,
                            );
                          } else if (action == 'edit') {
                            _edit(bookmark: bookmark);
                          } else if (action == 'remove') {
                            _save(
                              () => removeMeetingBookmark(
                                widget.folder,
                                bookmark.id,
                              ),
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'attachments',
                            child: Text('Attachments'),
                          ),
                          if (canEdit) ...const [
                            PopupMenuItem(
                              value: 'edit',
                              child: Text('Edit note and link'),
                            ),
                            PopupMenuItem(
                              value: 'remove',
                              child: Text('Remove bookmark'),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        if (canEdit && widget.position() != null)
          FilledButton(
            onPressed: _edit,
            child: const Text('Bookmark current time'),
          ),
      ],
    );
  }
}

Future<(String, String)?> _editDetails(
  BuildContext context,
  double time,
  MeetingBookmark? bookmark,
) {
  final form = GlobalKey<FormState>();
  var note = bookmark?.note ?? '';
  var document = bookmark?.document?.toString() ?? '';
  return showDialog<(String, String)>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Bookmark at ${clock(time)}'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: note,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Note (optional)'),
                maxLength: bookmarkNoteLimit,
                minLines: 2,
                maxLines: 4,
                onSaved: (value) => note = value ?? '',
              ),
              TextFormField(
                initialValue: document,
                decoration: const InputDecoration(
                  labelText: 'Document link (optional)',
                ),
                keyboardType: TextInputType.url,
                validator: (value) =>
                    (value ?? '').trim().isEmpty ||
                        bookmarkDocumentUrl(value!) != null
                    ? null
                    : 'Enter an HTTP or HTTPS link.',
                onSaved: (value) => document = value ?? '',
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final state = form.currentState!;
            if (!state.validate()) return;
            state.save();
            Navigator.of(context).pop((note, document));
          },
          child: const Text('Save bookmark'),
        ),
      ],
    ),
  );
}
